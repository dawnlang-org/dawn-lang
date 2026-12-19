cuda_tile.module @m {
  entry @qknorm_kv_gemma3_d256_bf16(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<f32>>, %arg2: tile<ptr<f32>>, %arg3: tile<ptr<i32>>, %arg4: tile<ptr<i32>>, %arg5: tile<ptr<bf16>>) {
    %0 = make_token : token
    %1 = assume div_by<16>, %arg4 : tile<ptr<i32>>
    %2 = make_tensor_view %1, shape = [3], strides = [1] : tensor_view<3xi32, strides=[1]>
    %3 = make_partition_view %2 : partition_view<tile=(1), padding_value = zero, tensor_view<3xi32, strides=[1]>, dim_map=[0]>
    %4, %5, %6 = get_tile_block_id : tile<i32>
    %7, %8 = load_view_tko weak %3[%4] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<3xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xi32>, token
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
    %17 = make_tensor_view %16, shape = [3], strides = [1] : tensor_view<3xi32, strides=[1]>
    %18 = make_partition_view %17 : partition_view<tile=(1), padding_value = zero, tensor_view<3xi32, strides=[1]>, dim_map=[0]>
    %19, %20 = load_view_tko weak %18[%4] token=%0 : partition_view<tile=(1), padding_value = zero, tensor_view<3xi32, strides=[1]>, dim_map=[0]>, tile<i32> -> tile<1xi32>, token
    %21 = reshape %19 : tile<1xi32> -> tile<i32>
    %22 = constant <i32: 511> : tile<i32>
    %23 = mini %21, %22 signed : tile<i32>
    %24 = constant <i32: 0> : tile<i32>
    %25 = maxi %24, %23 signed : tile<i32>
    %26 = constant <i32: 0> : tile<i32>
    %27 = assume div_by<16>, %arg1 : tile<ptr<f32>>
    %28 = offset %27, %26 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %29 = make_tensor_view %28, shape = [1, 256], strides = [256, 1] : tensor_view<1x256xf32, strides=[256, 1]>
    %30 = make_partition_view %29 : partition_view<tile=(1x256), padding_value = zero, tensor_view<1x256xf32, strides=[256, 1]>, dim_map=[0, 1]>
    %31, %32 = load_view_tko weak %30[%26, %26] token=%0 : partition_view<tile=(1x256), padding_value = zero, tensor_view<1x256xf32, strides=[256, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x256xf32>, token
    %33 = constant <i32: 0> : tile<i32>
    %34 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %35 = offset %34, %33 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %36 = make_tensor_view %35, shape = [512, 256], strides = [256, 1] : tensor_view<512x256xf32, strides=[256, 1]>
    %37 = make_partition_view %36 : partition_view<tile=(1x128), padding_value = zero, tensor_view<512x256xf32, strides=[256, 1]>, dim_map=[0, 1]>
    %38, %39 = load_view_tko weak %37[%25, %33] token=%0 : partition_view<tile=(1x128), padding_value = zero, tensor_view<512x256xf32, strides=[256, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x128xf32>, token
    %40 = constant <i32: 1> : tile<i32>
    %41, %42 = load_view_tko weak %37[%25, %40] token=%0 : partition_view<tile=(1x128), padding_value = zero, tensor_view<512x256xf32, strides=[256, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<1x128xf32>, token
    %43 = constant <i32: 0> : tile<i32>
    %44 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
    %45 = make_tensor_view %44, shape = [2, 3, 4, 256], strides = [3072, 1024, 256, 1] : tensor_view<2x3x4x256xbf16, strides=[3072, 1024, 256, 1]>
    %46 = make_partition_view %45 : partition_view<tile=(1x1x1x256), padding_value = zero, tensor_view<2x3x4x256xbf16, strides=[3072, 1024, 256, 1]>, dim_map=[0, 1, 2, 3]>
    %47, %48, %49 = get_tile_block_id : tile<i32>
    %50, %51, %52 = get_tile_block_id : tile<i32>
    %53, %54 = load_view_tko weak %46[%43, %4, %48, %52] token=%0 : partition_view<tile=(1x1x1x256), padding_value = zero, tensor_view<2x3x4x256xbf16, strides=[3072, 1024, 256, 1]>, dim_map=[0, 1, 2, 3]>, tile<i32> -> tile<1x1x1x256xbf16>, token
    %55 = reshape %53 : tile<1x1x1x256xbf16> -> tile<1x256xbf16>
    %56 = ftof %55 rounding<nearest_even> : tile<1x256xbf16> -> tile<1x256xf32>
    %57 = constant <i32: 1> : tile<i32>
    %58, %59 = load_view_tko weak %46[%57, %4, %48, %52] token=%0 : partition_view<tile=(1x1x1x256), padding_value = zero, tensor_view<2x3x4x256xbf16, strides=[3072, 1024, 256, 1]>, dim_map=[0, 1, 2, 3]>, tile<i32> -> tile<1x1x1x256xbf16>, token
    %60 = reshape %58 : tile<1x1x1x256xbf16> -> tile<1x256xbf16>
    %61 = ftof %60 rounding<nearest_even> : tile<1x256xbf16> -> tile<1x256xf32>
    %62 = mulf %56, %56 rounding<nearest_even> : tile<1x256xf32>
    %63 = reduce %62 dim=1 identities=[0.0 : f32] : tile<1x256xf32> -> tile<1xf32> (%64: tile<f32>, %65: tile<f32>) {
      %66 = addf %64, %65 rounding<nearest_even> : tile<f32>
      yield %66 : tile<f32>
    }
    %67 = reshape %63 : tile<1xf32> -> tile<1x1xf32>
    %68 = constant <f32: 0.00390625> : tile<1x1xf32>
    %69 = mulf %67, %68 rounding<nearest_even> : tile<1x1xf32>
    %70 = constant <f32: 9.999999974752427E-7> : tile<1x1xf32>
    %71 = addf %69, %70 rounding<nearest_even> : tile<1x1xf32>
    %72 = rsqrt %71 : tile<1x1xf32>
    %73 = constant <f32: 1.0> : tile<1x256xf32>
    %74 = addf %31, %73 rounding<nearest_even> : tile<1x256xf32>
    %75 = broadcast %72 : tile<1x1xf32> -> tile<1x256xf32>
    %76 = mulf %56, %75 rounding<nearest_even> : tile<1x256xf32>
    %77 = mulf %76, %74 rounding<nearest_even> : tile<1x256xf32>
    %78 = constant <i32: 0> : tile<i32>
    %79 = extract %77[%78, %78] : tile<1x256xf32> -> tile<1x128xf32>
    %80 = constant <i32: 1> : tile<i32>
    %81 = extract %77[%78, %80] : tile<1x256xf32> -> tile<1x128xf32>
    %82 = mulf %79, %38 rounding<nearest_even> : tile<1x128xf32>
    %83 = mulf %81, %41 rounding<nearest_even> : tile<1x128xf32>
    %84 = subf %82, %83 rounding<nearest_even> : tile<1x128xf32>
    %85 = mulf %81, %38 rounding<nearest_even> : tile<1x128xf32>
    %86 = mulf %79, %41 rounding<nearest_even> : tile<1x128xf32>
    %87 = addf %85, %86 rounding<nearest_even> : tile<1x128xf32>
    %88 = cat %84, %87 dim = 1 : tile<1x128xf32>, tile<1x128xf32> -> tile<1x256xf32>
    %89 = constant <i32: 32> : tile<i32>
    %90 = divi %9, %89 signed : tile<i32>
    %91 = constant <i32: 32> : tile<i32>
    %92 = remi %9, %91 signed : tile<i32>
    %93, %94, %95 = get_tile_block_id : tile<i32>
    %96 = constant <i32: 4> : tile<i32>
    %97 = muli %90, %96 : tile<i32>
    %98 = addi %97, %94 : tile<i32>
    %99 = constant <i32: 32> : tile<i32>
    %100 = muli %98, %99 : tile<i32>
    %101 = addi %100, %92 : tile<i32>
    %102 = constant <i32: 1024> : tile<i32>
    %103 = addi %101, %102 : tile<i32>
    %104 = constant <i32: 0> : tile<i32>
    %105 = assume div_by<16>, %arg5 : tile<ptr<bf16>>
    %106 = offset %105, %104 : tile<ptr<bf16>>, tile<i32> -> tile<ptr<bf16>>
    %107 = make_tensor_view %106, shape = [2048, 256], strides = [256, 1] : tensor_view<2048x256xbf16, strides=[256, 1]>
    %108 = make_partition_view %107 : partition_view<tile=(1x256), padding_value = zero, tensor_view<2048x256xbf16, strides=[256, 1]>, dim_map=[0, 1]>
    %109 = ftof %88 rounding<nearest_even> : tile<1x256xf32> -> tile<1x256xbf16>
    %110 = store_view_tko weak %109, %108[%101, %104] token=%0 : tile<1x256xbf16>, partition_view<tile=(1x256), padding_value = zero, tensor_view<2048x256xbf16, strides=[256, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    %111 = ftof %61 rounding<nearest_even> : tile<1x256xf32> -> tile<1x256xbf16>
    %112 = store_view_tko weak %111, %108[%103, %104] token=%110 : tile<1x256xbf16>, partition_view<tile=(1x256), padding_value = zero, tensor_view<2048x256xbf16, strides=[256, 1]>, dim_map=[0, 1]>, tile<i32> -> token
    return
  }
}
