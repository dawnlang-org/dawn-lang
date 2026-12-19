cuda_tile.module @m {
  entry @fa_bwd_dkdv_causal_tail_f32(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<bf16>>, %arg3: tile<ptr<bf16>>, %arg4: tile<ptr<f32>>, %arg5: tile<ptr<f32>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2, %3, %4 = get_tile_block_id : tile<i32>
    %5, %6, %7 = get_tile_block_id : tile<i32>
    %8 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
    %9 = make_tensor_view %8, shape = [4, 131, 64], strides = [8384, 64, 1] : tensor_view<4x131x64xbf16, strides=[8384, 64, 1]>
    %10 = make_partition_view %9 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<4x131x64xbf16, strides=[8384, 64, 1]>, dim_map=[0, 1, 2]>
    %11, %12, %13 = get_tile_block_id : tile<i32>
    %14, %15, %16 = get_tile_block_id : tile<i32>
    %17, %18, %19 = get_tile_block_id : tile<i32>
    %20, %21 = load_view_tko weak %10[%13, %14, %18] token=%0 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<4x131x64xbf16, strides=[8384, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x64xbf16>, token
    %22 = reshape %20 : tile<1x32x64xbf16> -> tile<32x64xbf16>
    %23 = permute %22 [1, 0] : tile<32x64xbf16> -> tile<64x32xbf16>
    %24 = assume div_by<16>, %arg2 : tile<ptr<bf16>>
    %25 = make_tensor_view %24, shape = [4, 131, 64], strides = [8384, 64, 1] : tensor_view<4x131x64xbf16, strides=[8384, 64, 1]>
    %26 = make_partition_view %25 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<4x131x64xbf16, strides=[8384, 64, 1]>, dim_map=[0, 1, 2]>
    %27, %28 = load_view_tko weak %26[%13, %14, %18] token=%0 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<4x131x64xbf16, strides=[8384, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x64xbf16>, token
    %29 = reshape %27 : tile<1x32x64xbf16> -> tile<32x64xbf16>
    %30 = permute %29 [1, 0] : tile<32x64xbf16> -> tile<64x32xbf16>
    %31 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %32 = offset %31, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %33 = make_tensor_view %32, shape = [12, 65, 64], strides = [4160, 64, 1] : tensor_view<12x65x64xbf16, strides=[4160, 64, 1]>
    %34 = make_partition_view %33 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<12x65x64xbf16, strides=[4160, 64, 1]>, dim_map=[0, 1, 2]>
    %35 = assume div_by<16>, %arg3 : tile<ptr<bf16>>
    %36 = offset %35, %1 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %37 = make_tensor_view %36, shape = [12, 65, 64], strides = [4160, 64, 1] : tensor_view<12x65x64xbf16, strides=[4160, 64, 1]>
    %38 = make_partition_view %37 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<12x65x64xbf16, strides=[4160, 64, 1]>, dim_map=[0, 1, 2]>
    %39 = assume div_by<16>, %arg4 : tile<ptr<f32>>
    %40 = offset %39, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %41 = make_tensor_view %40, shape = [12, 2, 65], strides = [130, 65, 1] : tensor_view<12x2x65xf32, strides=[130, 65, 1]>
    %42 = make_partition_view %41 : partition_view<tile=(1x1x32), padding_value = zero, tensor_view<12x2x65xf32, strides=[130, 65, 1]>, dim_map=[0, 1, 2]>
    %43 = constant <i32: 32> : tile<i32>
    %44 = muli %2, %43 : tile<i32>
    %45 = constant <i32: 66> : tile<i32>
    %46 = subi %44, %45 : tile<i32>
    %47 = constant <i32: 0> : tile<i32>
    %48 = maxi %46, %47 signed : tile<i32>
    %49 = constant <i32: 32> : tile<i32>
    %50 = divi %48, %49 signed : tile<i32>
    %51 = constant <i32: 3> : tile<i32>
    %52 = mini %50, %51 signed : tile<i32>
    %53 = constant <i32: 3> : tile<i32>
    %54 = subi %53, %52 : tile<i32>
    %55 = constant <i32: 3> : tile<i32>
    %56 = muli %55, %54 : tile<i32>
    %57 = constant <i32: 3> : tile<i32>
    %58 = muli %7, %57 : tile<i32>
    %59 = constant <f32: 0.0> : tile<32x64xf32>
    %60 = constant <f32: 0.0> : tile<32x64xf32>
    %61 = constant <i32: 1> : tile<i32>
    %62, %63 = for %64 in (%1 to %56, step %61) : tile<i32> iter_values(%65 = %59, %66 = %60) -> (tile<32x64xf32>, tile<32x64xf32>) {
      %67 = divi %64, %54 signed : tile<i32>
      %68 = muli %67, %54 : tile<i32>
      %69 = subi %64, %68 : tile<i32>
      %70 = addi %58, %67 : tile<i32>
      %71 = addi %52, %69 : tile<i32>
      %72, %73 = load_view_tko weak %34[%70, %71, %1] token=%0 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<12x65x64xbf16, strides=[4160, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x64xbf16>, token
      %74 = reshape %72 : tile<1x32x64xbf16> -> tile<32x64xbf16>
      %75 = constant <f32: 0.0> : tile<32x32xf32>
      %76 = mmaf %74, %23, %75 : tile<32x64xbf16>, tile<64x32xbf16>, tile<32x32xf32>
      %77 = constant <f32: 0.1803368777036667> : tile<32x32xf32>
      %78 = mulf %76, %77 rounding<nearest_even> : tile<32x32xf32>
      %79 = constant <i32: 32> : tile<i32>
      %80 = muli %71, %79 : tile<i32>
      %81 = reshape %80 : tile<i32> -> tile<1x1xi32>
      %82 = broadcast %81 : tile<1x1xi32> -> tile<32x1xi32>
      %83 = iota : tile<32xi32>
      %84 = reshape %83 : tile<32xi32> -> tile<32x1xi32>
      %85 = addi %82, %84 : tile<32x1xi32>
      %86 = iota : tile<1xi32>
      %87 = reshape %86 : tile<1xi32> -> tile<1x1xi32>
      %88 = broadcast %87 : tile<1x1xi32> -> tile<32x1xi32>
      %89 = constant <i32: 0> : tile<32x1xi32>
      %90 = muli %88, %89 : tile<32x1xi32>
      %91 = addi %85, %90 : tile<32x1xi32>
      %92 = constant <i32: 32> : tile<i32>
      %93 = muli %2, %92 : tile<i32>
      %94 = reshape %93 : tile<i32> -> tile<1x1xi32>
      %95 = broadcast %94 : tile<1x1xi32> -> tile<1x32xi32>
      %96 = iota : tile<1xi32>
      %97 = reshape %96 : tile<1xi32> -> tile<1x1xi32>
      %98 = broadcast %97 : tile<1x1xi32> -> tile<1x32xi32>
      %99 = constant <i32: 0> : tile<1x32xi32>
      %100 = muli %98, %99 : tile<1x32xi32>
      %101 = addi %95, %100 : tile<1x32xi32>
      %102 = iota : tile<32xi32>
      %103 = reshape %102 : tile<32xi32> -> tile<1x32xi32>
      %104 = addi %101, %103 : tile<1x32xi32>
      %105 = constant <i32: 131> : tile<1x32xi32>
      %106 = cmpi less_than %104, %105, signed : tile<1x32xi32> -> tile<1x32xi1>
      %107 = constant <i32: 65> : tile<32x1xi32>
      %108 = cmpi less_than %91, %107, signed : tile<32x1xi32> -> tile<32x1xi1>
      %109 = broadcast %108 : tile<32x1xi1> -> tile<32x32xi1>
      %110 = broadcast %106 : tile<1x32xi1> -> tile<32x32xi1>
      %111 = constant <i1: 0> : tile<32x32xi1>
      %112 = select %109, %110, %111 : tile<32x32xi1>, tile<32x32xi1>
      %113 = constant <i32: 66> : tile<32x1xi32>
      %114 = addi %91, %113 : tile<32x1xi32>
      %115 = broadcast %104 : tile<1x32xi32> -> tile<32x32xi32>
      %116 = broadcast %114 : tile<32x1xi32> -> tile<32x32xi32>
      %117 = cmpi less_than_or_equal %115, %116, signed : tile<32x32xi32> -> tile<32x32xi1>
      %118 = constant <i1: 0> : tile<32x32xi1>
      %119 = select %112, %117, %118 : tile<32x32xi1>, tile<32x32xi1>
      %120 = constant <f32: -Infinity> : tile<32x32xf32>
      %121 = select %119, %78, %120 : tile<32x32xi1>, tile<32x32xf32>
      %122 = constant <i32: 0> : tile<i32>
      %123, %124 = load_view_tko weak %42[%70, %122, %71] token=%0 : partition_view<tile=(1x1x32), padding_value = zero, tensor_view<12x2x65xf32, strides=[130, 65, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x1x32xf32>, token
      %125 = reshape %123 : tile<1x1x32xf32> -> tile<32x1xf32>
      %126 = broadcast %125 : tile<32x1xf32> -> tile<32x32xf32>
      %127 = subf %121, %126 rounding<nearest_even> : tile<32x32xf32>
      %128 = exp2 %127 flush_to_zero : tile<32x32xf32>
      %129, %130 = load_view_tko weak %38[%70, %71, %1] token=%0 : partition_view<tile=(1x32x64), padding_value = zero, tensor_view<12x65x64xbf16, strides=[4160, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x32x64xbf16>, token
      %131 = reshape %129 : tile<1x32x64xbf16> -> tile<32x64xbf16>
      %132 = ftof %128 rounding<nearest_even> : tile<32x32xf32> -> tile<32x32xbf16>
      %133 = permute %132 [1, 0] : tile<32x32xbf16> -> tile<32x32xbf16>
      %134 = mmaf %133, %131, %66 : tile<32x32xbf16>, tile<32x64xbf16>, tile<32x64xf32>
      %135 = constant <f32: 0.0> : tile<32x32xf32>
      %136 = mmaf %131, %30, %135 : tile<32x64xbf16>, tile<64x32xbf16>, tile<32x32xf32>
      %137 = constant <i32: 1> : tile<i32>
      %138, %139 = load_view_tko weak %42[%70, %137, %71] token=%0 : partition_view<tile=(1x1x32), padding_value = zero, tensor_view<12x2x65xf32, strides=[130, 65, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> tile<1x1x32xf32>, token
      %140 = reshape %138 : tile<1x1x32xf32> -> tile<32x1xf32>
      %141 = broadcast %140 : tile<32x1xf32> -> tile<32x32xf32>
      %142 = subf %136, %141 rounding<nearest_even> : tile<32x32xf32>
      %143 = mulf %128, %142 rounding<nearest_even> : tile<32x32xf32>
      %144 = ftof %143 rounding<nearest_even> : tile<32x32xf32> -> tile<32x32xbf16>
      %145 = permute %144 [1, 0] : tile<32x32xbf16> -> tile<32x32xbf16>
      %146 = mmaf %145, %74, %65 : tile<32x32xbf16>, tile<32x64xbf16>, tile<32x64xf32>
      continue %146, %134 : tile<32x64xf32>, tile<32x64xf32>
    }
    %147 = assume div_by<16>, %arg5 : tile<ptr<f32>>
    %148 = offset %147, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %149 = make_tensor_view %148, shape = [4, 131, 64], strides = [8384, 64, 1] : tensor_view<4x131x64xf32, strides=[8384, 64, 1]>
    %150 = make_partition_view %149 : partition_view<tile=(1x32x64), tensor_view<4x131x64xf32, strides=[8384, 64, 1]>, dim_map=[0, 1, 2]>
    %151 = constant <i32: 33536> : tile<i32>
    %152 = assume div_by<16>, %arg5 : tile<ptr<f32>>
    %153 = offset %152, %151 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %154 = make_tensor_view %153, shape = [4, 131, 64], strides = [8384, 64, 1] : tensor_view<4x131x64xf32, strides=[8384, 64, 1]>
    %155 = make_partition_view %154 : partition_view<tile=(1x32x64), tensor_view<4x131x64xf32, strides=[8384, 64, 1]>, dim_map=[0, 1, 2]>
    %156 = constant <f32: 0.125> : tile<32x64xf32>
    %157 = mulf %62, %156 rounding<nearest_even> : tile<32x64xf32>
    %158 = reshape %157 : tile<32x64xf32> -> tile<1x32x64xf32>
    %159 = store_view_tko weak %158, %150[%7, %2, %1] token=%0 : tile<1x32x64xf32>, partition_view<tile=(1x32x64), tensor_view<4x131x64xf32, strides=[8384, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    %160 = reshape %63 : tile<32x64xf32> -> tile<1x32x64xf32>
    %161 = store_view_tko weak %160, %155[%7, %2, %1] token=%159 : tile<1x32x64xf32>, partition_view<tile=(1x32x64), tensor_view<4x131x64xf32, strides=[8384, 64, 1]>, dim_map=[0, 1, 2]>, tile<i32> -> token
    return
  }
}
