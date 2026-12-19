cuda_tile.module @m {
  entry @qknorm_kv_interleaved_p64_bf16(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<f32>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<i32>>, %arg4: tile<ptr<i32>>, %arg5: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = assume div_by<16>, %arg4 : tile<ptr<i32>>
    %2 = make_tensor_view %1, shape = [2], strides = [1] : tensor_view<2xi32, strides=[1]>
    %3 = make_partition_view %2 : partition_view<tile=(1), padding_value = zero, tensor_view<2xi32, strides=[1]>, dim_map=[0]>
    %4, %5, %6 = get_tile_block_id : tile<i32>
    %7, %8 = load_view_tko weak %3[%4] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<2xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xi32>, token
    %9 = reshape %7 : tile<1xi32> -> tile<i32>
    %10 = constant <i32: 0> : tile<i32>
    %11 = cmpi less_than %9, %10, signed : tile<i32> -> tile<i1>
    %12 = constant <i32: 256> : tile<i32>
    %13 = cmpi greater_than_or_equal %9, %12, signed : tile<i32> -> tile<i1>
    %14 = constant <i1: 1> : tile<i1>
    %15 = select %11, %14, %13 : tile<i1>, tile<i1>
    if %15 {
      return
    } else {
      yield
    }
    %16 = assume div_by<16>, %arg3 : tile<ptr<i32>>
    %17 = make_tensor_view %16, shape = [2], strides = [1] : tensor_view<2xi32, strides=[1]>
    %18 = make_partition_view %17 : partition_view<tile=(1), padding_value = zero, tensor_view<2xi32, strides=[1]>, dim_map=[0]>
    %19, %20 = load_view_tko weak %18[%4] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<2xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xi32>, token
    %21 = reshape %19 : tile<1xi32> -> tile<i32>
    %22 = constant <i32: 127> : tile<i32>
    %23 = mini %21, %22 signed : tile<i32>
    %24 = constant <i32: 0> : tile<i32>
    %25 = maxi %24, %23 signed : tile<i32>
    %26 = constant <i32: 0> : tile<i32>
    %27 = assume div_by<16>, %arg1 : tile<ptr<f32>>
    %28 = offset %27, %26 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %29 = make_tensor_view %28, shape = [1, 64], strides = [64, 1] : tensor_view<1x64xf32, strides=[64, 1]>
    %30 = make_partition_view %29 : partition_view<tile=(1x64), padding_value = zero, tensor_view<1x64xf32, strides=[64, 1]>, dim_map=[0, 1]>
    %31, %32 = load_view_tko weak %30[%26, %26] token=%0 : partition_view<tile=(1x64), padding_value = zero, tensor_view<1x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x64xf32>, token
    %33 = constant <i32: 0> : tile<i32>
    %34 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %35 = offset %34, %33 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %36 = make_tensor_view %35, shape = [128, 64], strides = [64, 1] : tensor_view<128x64xf32, strides=[64, 1]>
    %37 = make_partition_view %36 : partition_view<tile=(1x32), padding_value = zero, tensor_view<128x64xf32, strides=[64, 1]>, dim_map=[0, 1]>
    %38, %39 = load_view_tko weak %37[%25, %33] token=%0 : partition_view<tile=(1x32), padding_value = zero, tensor_view<128x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x32xf32>, token
    %40 = constant <i32: 1> : tile<i32>
    %41, %42 = load_view_tko weak %37[%25, %40] token=%0 : partition_view<tile=(1x32), padding_value = zero, tensor_view<128x64xf32, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x32xf32>, token
    %43 = constant <i32: 0> : tile<i32>
    %44 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %45 = make_tensor_view %44, shape = [2, 2, 2, 64], strides = [256, 128, 64, 1] : tensor_view<2x2x2x64xbf16, strides=[256, 128, 64, 1]>
    %46 = make_partition_view %45 : partition_view<tile=(1x1x1x64), padding_value = zero, tensor_view<2x2x2x64xbf16, strides=[256, 128, 64, 1]>, dim_map=[0, 1, 2, 3]>
    %47, %48, %49 = get_tile_block_id : tile<i32>
    %50, %51, %52 = get_tile_block_id : tile<i32>
    %53, %54 = load_view_tko weak %46[%43, %4, %48, %52] token=%0 : partition_view<tile=(1x1x1x64), padding_value = zero, tensor_view<2x2x2x64xbf16, strides=[256, 128, 64, 1]>, dim_map=[0, 1, 2, 3]>, tile<i32> -> tile<1x1x1x64xbf16>, token
    %55 = reshape %53 : tile<1x1x1x64xbf16> -> tile<1x64xbf16>
    %56 = ftof %55 rounding<nearest_even> : tile<1x64xbf16> -> tile<1x64xf32>
    %57 = constant <i32: 1> : tile<i32>
    %58, %59 = load_view_tko weak %46[%57, %4, %48, %52] token=%0 : partition_view<tile=(1x1x1x64), padding_value = zero, tensor_view<2x2x2x64xbf16, strides=[256, 128, 64, 1]>, dim_map=[0, 1, 2, 3]>, tile<i32> -> tile<1x1x1x64xbf16>, token
    %60 = reshape %58 : tile<1x1x1x64xbf16> -> tile<1x64xbf16>
    %61 = ftof %60 rounding<nearest_even> : tile<1x64xbf16> -> tile<1x64xf32>
    %62 = mulf %56, %56 rounding<nearest_even> : tile<1x64xf32>
    %63 = reduce %62 dim=1 identities=[0.0 : f32] : tile<1x64xf32> -> tile<1xf32> (%64: tile<f32>, %65: tile<f32>) {
      %66 = addf %64, %65 rounding<nearest_even> : tile<f32>
      yield %66 : tile<f32>
    }
    %67 = reshape %63 : tile<1xf32> -> tile<1x1xf32>
    %68 = constant <f32: 0.015625> : tile<1x1xf32>
    %69 = mulf %67, %68 rounding<nearest_even> : tile<1x1xf32>
    %70 = constant <f32: 9.999999974752427E-7> : tile<1x1xf32>
    %71 = addf %69, %70 rounding<nearest_even> : tile<1x1xf32>
    %72 = rsqrt %71 : tile<1x1xf32>
    %73 = constant <f32: 0.0> : tile<1x64xf32>
    %74 = addf %31, %73 rounding<nearest_even> : tile<1x64xf32>
    %75 = broadcast %72 : tile<1x1xf32> -> tile<1x64xf32>
    %76 = mulf %56, %75 rounding<nearest_even> : tile<1x64xf32>
    %77 = mulf %76, %74 rounding<nearest_even> : tile<1x64xf32>
    %78 = constant <i32: 0> : tile<i32>
    %79 = reshape %77 : tile<1x64xf32> -> tile<1x32x2xf32>
    %80 = extract %79[%78, %78, %78] : tile<1x32x2xf32> -> tile<1x32x1xf32>
    %81 = constant <i32: 1> : tile<i32>
    %82 = extract %79[%78, %78, %81] : tile<1x32x2xf32> -> tile<1x32x1xf32>
    %83 = reshape %38 : tile<1x32xf32> -> tile<1x32x1xf32>
    %84 = reshape %41 : tile<1x32xf32> -> tile<1x32x1xf32>
    %85 = mulf %80, %83 rounding<nearest_even> : tile<1x32x1xf32>
    %86 = mulf %82, %84 rounding<nearest_even> : tile<1x32x1xf32>
    %87 = subf %85, %86 rounding<nearest_even> : tile<1x32x1xf32>
    %88 = mulf %82, %83 rounding<nearest_even> : tile<1x32x1xf32>
    %89 = mulf %80, %84 rounding<nearest_even> : tile<1x32x1xf32>
    %90 = addf %88, %89 rounding<nearest_even> : tile<1x32x1xf32>
    %91 = cat %87, %90 dim = 2 : tile<1x32x1xf32>, tile<1x32x1xf32> -> tile<1x32x2xf32>
    %92 = reshape %91 : tile<1x32x2xf32> -> tile<1x64xf32>
    %93 = constant <i32: 64> : tile<i32>
    %94 = divi %9, %93 signed : tile<i32>
    %95 = constant <i32: 64> : tile<i32>
    %96 = remi %9, %95 signed : tile<i32>
    %97, %98, %99 = get_tile_block_id : tile<i32>
    %100 = constant <i32: 2> : tile<i32>
    %101 = muli %94, %100 : tile<i32>
    %102 = addi %101, %98 : tile<i32>
    %103 = constant <i32: 64> : tile<i32>
    %104 = muli %102, %103 : tile<i32>
    %105 = addi %104, %96 : tile<i32>
    %106 = constant <i32: 512> : tile<i32>
    %107 = addi %105, %106 : tile<i32>
    %108 = constant <i32: 0> : tile<i32>
    %109 = assume div_by<16>, %arg5 : tile<ptr<bf16>>
    %110 = offset %109, %108 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %111 = make_tensor_view %110, shape = [1024, 64], strides = [64, 1] : tensor_view<1024x64xbf16, strides=[64, 1]>
    %112 = make_partition_view %111 : partition_view<tile=(1x64), padding_value = zero, tensor_view<1024x64xbf16, strides=[64, 1]>, dim_map=[0, 1]>
    %113 = ftof %92 rounding<nearest_even> : tile<1x64xf32> -> tile<1x64xbf16>
    %114 = store_view_tko weak %113, %112[%105, %108] token=%0 : tile<1x64xbf16>, partition_view<tile=(1x64), padding_value = zero, tensor_view<1024x64xbf16, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    %115 = ftof %61 rounding<nearest_even> : tile<1x64xf32> -> tile<1x64xbf16>
    %116 = store_view_tko weak %115, %112[%107, %108] token=%114 : tile<1x64xbf16>, partition_view<tile=(1x64), padding_value = zero, tensor_view<1024x64xbf16, strides=[64, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
